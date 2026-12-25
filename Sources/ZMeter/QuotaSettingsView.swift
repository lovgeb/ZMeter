import AppKit
import SwiftUI
import ZMeterCore

/// Tabbed settings content rendered inside the detached Settings macOS window.
/// Organizes General, Menu Bar, Providers, Alerts, and CLI
/// while preserving live `Store` reactivity and existing layout helpers.
struct QuotaSettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var selectedTab: SettingsTab = .menuBar
    var apiKeyInputBinding: Binding<String>?
    var screenDescriptorsProvider: @MainActor () -> [NotchScreenDescriptor] = {
        NSScreen.screens.map(NotchScreenDescriptor.init(screen:))
    }

    @State private var localApiKeyInput = ""
    @State private var showAllMenuBarCandidates = false
    @State private var showAvailableTopBarProviders = false
    @State private var showHiddenProviders = false
    @State private var copiedCLIPathSnippet = false
    @State private var copiedCLIQuickStart = false
    @State private var screenRefreshToken = 0

    struct NotchHUDSettingsAvailability: Equatable {
        let hasPhysicalNotch: Bool
        let isHUDEnabled: Bool
        let displayTarget: NotchHUDDisplayTarget

        var isHiddenOnNonNotchedMac: Bool {
            isHUDEnabled && !hasPhysicalNotch && displayTarget == .builtInNotch
        }

        var isPreviewActive: Bool {
            isHUDEnabled && !isHiddenOnNonNotchedMac
        }
    }

    static let maxInlineUnselectedMenuBarCandidates = 2

    private var apiKeyInput: Binding<String> {
        apiKeyInputBinding ?? $localApiKeyInput
    }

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
        let settings = store.quotaSettings
        VStack(alignment: .leading, spacing: 10) {
            switch selectedTab {
            case .general:
                generalTabContent
            case .menuBar:
                menuBarTabContent
            case .providers:
                providersTabContent
            case .alerts:
                alertsTabContent
            case .cli:
                cliTabContent
            }
        }
        .cardSurface(.elevated)
        .onChange(of: settings.hiddenProviderKeys.isEmpty) { isEmpty in
            if isEmpty {
                showHiddenProviders = false
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
        ) { _ in
            screenRefreshToken += 1
        }
    }

    private var generalTabContent: some View {
        let settings = store.quotaSettings
        let visibleUnavailable = store.unavailableQuotaProviders.filter { !settings.isProviderHidden($0) }
        return VStack(alignment: .leading, spacing: 10) {
            launchAtLoginSection()
            GlobalHotkeyRecorderRow()
            refreshCadenceSection()
            providerStatusChecksSection()
            CardHairline()
            KeepAwakeSettingsSection()
            CardHairline()
            portablePreferencesSection()
            CardHairline()
            diagnosticsFooterSection(visibleUnavailable: visibleUnavailable)
        }
    }

    private var providersTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            providersAndKeysSection()
            CardHairline()
            Text(L("Keys are stored securely in macOS Keychain."))
                .font(ZType.micro)
                .foregroundStyle(Color.secondary.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var alertsTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            alertsSection(settings: store.quotaSettings)
        }
    }

    private var cliTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            commandLineSection()
        }
    }

    private var menuBarTabContent: some View {
        let detected = store.quotas
        let settings = store.quotaSettings
        let shownStatusBar = store.statusBarQuotas
        let shownStatusBarKeys = Set(shownStatusBar.map(\.canonicalKey))

        let detectedByKey = Dictionary(
            detected.map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let visibleDetected = detected.filter { !settings.isProviderHidden($0.canonicalKey) }
        let customizedSelectedKeys = settings.statusBarProviderKeys.filter { !settings.isProviderHidden($0) }
        let effectiveSelectedKeys: [String] = (settings.hasCustomized && !customizedSelectedKeys.isEmpty)
            ? customizedSelectedKeys
            : shownStatusBar.map(\.canonicalKey)

        let windowDetected = visibleDetected.filter(\.hasWindowQuota)
        let allDetectedWindowQuotas: [ProviderQuota] = {
            var seen = Set<String>()
            var result: [ProviderQuota] = []
            for quota in detected where quota.hasWindowQuota {
                if seen.insert(quota.canonicalKey).inserted {
                    result.append(quota)
                }
            }
            return result
        }()
        let hasAnyDetectedWindowQuota = !allDetectedWindowQuotas.isEmpty
        let windowByKey = Dictionary(
            windowDetected.map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let candidates: [MenuBarCandidate] = {
            var seen = Set<String>()
            var rows: [MenuBarCandidate] = []
            for key in effectiveSelectedKeys where seen.insert(key).inserted {
                let quota = windowByKey[key]
                rows.append(MenuBarCandidate(
                    key: key,
                    displayName: quota?.provider ?? QuotaParser.displayName(forProvider: key),
                    quota: quota,
                    isSelected: true
                ))
            }
            for quota in windowDetected where seen.insert(quota.canonicalKey).inserted {
                rows.append(MenuBarCandidate(
                    key: quota.canonicalKey,
                    displayName: quota.provider,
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
            !$0.metrics.isEmpty && !shownStatusBarKeys.contains($0.canonicalKey)
        }
        let supplementaryByKey = Dictionary(
            supplementaryCandidates.map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let enabledSupplementary: [ProviderQuota] = settings.hasCustomized
            ? settings.todayCardProviderKeys.compactMap { supplementaryByKey[$0] }
            : []
        let enabledKeySet = Set(enabledSupplementary.map(\.canonicalKey))
        let availableSupplementary = supplementaryCandidates.filter { !enabledKeySet.contains($0.canonicalKey) }
        let hiddenProviderItems = settings.hiddenProviderKeys.map { key in
            HiddenProviderItem(
                key: key,
                name: detectedByKey[key]?.provider ?? QuotaParser.displayName(forProvider: key)
            )
        }
        let visibleUnavailable = store.unavailableQuotaProviders.filter { !settings.isProviderHidden($0) }
        let previewNow = store.statusBarNow
        let preview = Self.previewQuotaMode(
            shownStatusBar: shownStatusBar,
            hasAnyDetectedWindowQuota: hasAnyDetectedWindowQuota,
            hasVisibleWindowQuota: !windowDetected.isEmpty,
            settings: settings,
            now: store.statusBarNow
        )
        let previewMode = preview.mode
        let previewTokens = store.snapshot.map { Fmt.tokens($0.today.tokens) } ?? "123.5K"

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 6) {
                    Text(L("MENU BAR"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if settings.statusBarSourceMode == .autoLimiting {
                        autoLimitingHeaderBadge(colorScheme: colorScheme)
                    } else {
                        Text("\(selectedCount)/\(QuotaDisplaySettings.maxStatusBarProviders)")
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                                in: Capsule()
                            )
                    }
                }
                .frame(height: 18)

                menuBarSourceRow(reduceMotion: reduceMotion)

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
                    QuotaSettingsPreviewWell(
                        statusBarState: store.statusBarState,
                        shownStatusBar: shownStatusBar,
                        hasAnyDetectedWindowQuota: hasAnyDetectedWindowQuota,
                        hasVisibleWindowQuota: !windowDetected.isEmpty,
                        settings: settings,
                        tokens: previewTokens,
                        reduceMotion: reduceMotion,
                        tooltip: styleTooltip(
                            mode: previewMode,
                            orientation: settings.quotaOrientation,
                            isSample: preview.isSample
                        )
                    )
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(L("Readout"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                    CapsuleSegmentedPicker(
                        options: StatusBarReadoutMode.allCases,
                        title: { $0.shortTitle },
                        selection: Binding(
                            get: { store.quotaSettings.readoutMode },
                            set: { store.setStatusBarReadoutMode($0) }
                        ),
                        expandEqually: true
                    )
                }

                defaultStyleRow(settings: settings)

                if settings.statusBarSourceMode == .autoLimiting {
                    autoLimitingContent(
                        allDetectedWindowQuotas: allDetectedWindowQuotas,
                        colorScheme: colorScheme,
                        reduceMotion: reduceMotion
                    )
                } else {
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
                        VStack(spacing: 4) {
                            ForEach(selectedCandidates + visibleUnselectedCandidates) { item in
                                menuBarRow(
                                    item: item,
                                    settings: settings,
                                    selectedKeys: effectiveSelectedKeys,
                                    selectedCount: selectedCount,
                                    activeSelectedCount: activeSelectedCount
                                )
                            }
                            if overflowUnselectedCount > 0 {
                                menuBarOverflowButton(
                                    count: overflowUnselectedCount,
                                    atCapacity: atMenuBarCapacity
                                )
                            }
                        }
                    }
                }
            }

            CardHairline()

            topBarSection(
                enabledSupplementary: enabledSupplementary,
                availableSupplementary: availableSupplementary,
                hasMenuBarQuotas: !shownStatusBar.isEmpty
            )

            if !hiddenProviderItems.isEmpty {
                hiddenProvidersSection(
                    items: hiddenProviderItems,
                    detectedByKey: detectedByKey
                )
            }
            CardHairline()

            notchHUDSection(settings: settings)
        }
        .onChange(of: availableSupplementary.isEmpty) { isEmpty in
            if isEmpty {
                showAvailableTopBarProviders = false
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
            DefaultStyleMenuButton(selectedStyle: settings.defaultProviderStyle) { chosen in
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    store.setDefaultProviderStyle(chosen)
                }
            }
        }
        .hoverRowHighlight()
    }

    static func unavailableQuotaNotice(
        providers: [String],
        chinese: Bool = prefersChinese
    ) -> String {
        let list = providers.joined(separator: " · ")
        return chinese
            ? "\(list)：暂无实时配额数据"
            : "\(list): no live quota data available"
    }

    private func refreshCadenceSection() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Refresh"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Picker(
                    L("Refresh"),
                    selection: Binding(
                        get: { store.quotaSettings.refreshInterval },
                        set: { store.setRefreshInterval($0) }
                    )
                ) {
                    ForEach(RefreshInterval.allCases) { interval in
                        Text(interval.displayTitle()).tag(interval)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            .hoverRowHighlight()
            .accessibilityElement(children: .combine)

            Text(L("Auto: 1 min on power, 3 min on battery (3× slower when idle)"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func providerStatusChecksSection() -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Provider status checks"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(L("Show outage badges for tracked providers"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { store.quotaSettings.providerStatusChecksEnabled },
                set: { store.setProviderStatusChecksEnabled($0) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func diagnosticsFooterSection(visibleUnavailable: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Text(L("Subscriptions are detected automatically."))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    store.openLogs()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 9, weight: .medium))
                        Text(L("Open Logs"))
                            .font(ZType.microSemibold)
                    }
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 5,
                    verticalPadding: 2,
                    cornerRadius: 4,
                    baseOpacity: 0.06
                ))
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

    private func commandLineSection() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("COMMAND LINE"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                cliStatusBadge()
            }

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("zmeter CLI"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                    Text(store.cliInstallPath ?? L("Symlink zmeter onto PATH for terminal statuslines and scripts."))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Button {
                    _ = store.installCLI()
                } label: {
                    Text(store.cliInstallPath != nil ? L("Reinstall CLI") : L("Install CLI"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(
                    HoverPillButtonStyle(
                        horizontalPadding: 8,
                        verticalPadding: 3,
                        cornerRadius: 6,
                        baseOpacity: 0.08
                    )
                )
                .fixedSize()
            }
            .hoverRowHighlight()

            if let notice = store.cliInstallNotice {
                Text(notice.message)
                    .font(ZType.micro)
                    .foregroundStyle(cliNoticeColor(for: notice.kind))
                    .fixedSize(horizontal: false, vertical: true)
            }

            cliSnippetRows()
        }
    }

    @ViewBuilder
    private func cliSnippetRows() -> some View {
        if store.cliNeedsPathSetup {
            let snippet = CLIInstaller.pathExportSnippet()
            cliCommandRow(
                label: L("Add to PATH"),
                command: snippet,
                copied: copiedCLIPathSnippet
            ) {
                store.copyToPasteboard(snippet)
                copiedCLIPathSnippet = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    copiedCLIPathSnippet = false
                }
            }
        }

        if store.cliInstallPath != nil {
            cliCommandRow(
                label: L("Quick start"),
                command: CLIInstaller.quickStartCommand,
                copied: copiedCLIQuickStart
            ) {
                store.copyToPasteboard(CLIInstaller.quickStartCommand)
                copiedCLIQuickStart = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    copiedCLIQuickStart = false
                }
            }
        }
    }

    private func cliStatusBadge() -> some View {
        let title: String
        let color: Color
        if store.cliInstallPath == nil {
            title = L("Not installed")
            color = Color.secondary
        } else if store.cliNeedsPathSetup {
            title = L("Not on PATH")
            color = ZColor.warning(for: colorScheme)
        } else {
            title = L("Installed")
            color = ZColor.positive(for: colorScheme)
        }
        return Text(title)
            .font(ZType.microMedium)
            .foregroundStyle(color)
    }

    private func cliNoticeColor(for kind: Store.QuotaStatusNotice.Kind) -> Color {
        switch kind {
        case .success:
            ZColor.positive(for: colorScheme)
        case .warning:
            ZColor.warning(for: colorScheme)
        case .error:
            ZColor.critical(for: colorScheme)
        }
    }

    private func cliCommandRow(
        label: String,
        command: String,
        copied: Bool,
        onCopy: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
            MetricWell(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 7) {
                HStack(alignment: .center, spacing: 6) {
                    Text(command)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color.primary.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                    Button(action: onCopy) {
                        Text(copied ? L("Copied") : L("Copy"))
                            .font(ZType.microSemibold)
                            .foregroundStyle(copied ? ZColor.positive(for: colorScheme) : Color.primary)
                            .lineLimit(1)
                    }
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 7,
                        verticalPadding: 2.5,
                        cornerRadius: 5,
                        baseOpacity: 0.11
                    ))
                    .fixedSize()
                }
            }
        }
    }

    private func portablePreferencesSection() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("PORTABLE PREFERENCES"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(L("Versioned JSON"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Display, alerts & subscriptions"))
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
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 8,
                    verticalPadding: 3,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                )
            )

            Button {
                store.importPortablePreferences()
            } label: {
                Text(L("Import…"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 8,
                    verticalPadding: 3,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                )
            )
        }
        .fixedSize()
    }

    private func portablePreferencesNoticeStrip(_ notice: Store.PortablePreferencesNotice) -> some View {
        let tint: Color = switch notice.kind {
        case .success:
            ZColor.positive(for: colorScheme)
        case .warning:
            ZColor.warning(for: colorScheme)
        case .error:
            ZColor.critical(for: colorScheme)
        }
        let iconName = switch notice.kind {
        case .success:
            "checkmark.circle.fill"
        case .warning:
            "exclamationmark.triangle.fill"
        case .error:
            "exclamationmark.circle.fill"
        }
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .center, spacing: 6) {
            Image(systemName: iconName)
                .font(.system(size: 11))
                .foregroundStyle(tint)
            Text(notice.message)
                .font(ZType.micro)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            portablePreferencesNoticeActions(notice: notice, tint: tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(tint.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay { shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5) }
    }

    @ViewBuilder
    private func portablePreferencesNoticeActions(
        notice: Store.PortablePreferencesNotice,
        tint: Color
    ) -> some View {
        if notice.canUndo, store.canUndoPortablePreferencesImport {
            Button {
                store.undoLastPortablePreferencesImport()
            } label: {
                Text(L("Undo"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(tint)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 2,
                    cornerRadius: 999,
                    baseOpacity: 0.12
                )
            )
        }
        Button {
            store.dismissPortablePreferencesNotice()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint.opacity(0.85))
                .frame(width: 16, height: 16)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 0,
            verticalPadding: 0,
            cornerRadius: 4,
            baseOpacity: 0.08
        ))
        .accessibleIconButton(L("Dismiss"))
    }

    private func launchAtLoginSection() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Launch at Login"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { _ in
                        let toggle = { store.toggleLaunchAtLogin() }
                        if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                            withAnimation(anim, toggle)
                        } else {
                            toggle()
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
            }
            .hoverRowHighlight()
            .accessibilityElement(children: .combine)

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
        let warningColor = ZColor.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(warningColor)
                    .padding(.top, 1)
                Text(L("Approval required in System Settings › Login Items"))
                    .font(ZType.micro)
                    .foregroundStyle(warningColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .center, spacing: 6) {
                Button {
                    store.openLoginItemsSettings()
                } label: {
                    Text(L("Open Login Items"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(
                    HoverPillButtonStyle(
                        horizontalPadding: 7,
                        verticalPadding: 3,
                        cornerRadius: 999,
                        baseOpacity: 0.10
                    )
                )
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(warningColor.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay { shape.strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5) }
    }

    private func launchAtLoginFailureStrip(message: String) -> some View {
        let criticalColor = ZColor.critical(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(criticalColor)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Launch at Login failed"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(criticalColor)
                    if !trimmed.isEmpty {
                        Text(trimmed)
                            .font(ZType.micro)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(alignment: .center, spacing: 6) {
                launchAtLoginActionButton(title: L("Retry")) {
                    performMicroAction { store.toggleLaunchAtLogin() }
                }
                launchAtLoginActionButton(title: L("Open Login Items")) {
                    store.openLoginItemsSettings()
                }
                Spacer(minLength: 4)
                launchAtLoginActionButton(
                    title: L("Dismiss"),
                    foreground: .secondary,
                    baseOpacity: 0.06
                ) {
                    performMicroAction { store.dismissLaunchAtLoginError() }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(criticalColor.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay { shape.strokeBorder(criticalColor.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5) }
    }

    private func performMicroAction(_ action: () -> Void) {
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, action)
        } else {
            action()
        }
    }

    private func launchAtLoginActionButton(
        title: String,
        foreground: Color = .primary,
        baseOpacity: Double = 0.10,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ZType.microMedium)
                .foregroundStyle(foreground)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 7,
                verticalPadding: 3,
                cornerRadius: 999,
                baseOpacity: baseOpacity
            )
        )
    }

    private func notchHUDSection(settings: QuotaDisplaySettings) -> some View {
        _ = screenRefreshToken
        let availability = NotchHUDSettingsAvailability(
            hasPhysicalNotch: NotchGeometry.hasPhysicalNotch(in: screenDescriptorsProvider()),
            isHUDEnabled: settings.notchHUDEnabled,
            displayTarget: settings.notchHUDDisplayTarget
        )
        let previewSnapshot = NotchHUDSnapshot.build(
            liveAgents: store.liveAgents,
            statusBarQuotas: store.statusBarQuotas,
            activeQuotas: store.activeQuotas,
            settings: settings,
            quotaHealth: store.quotaHealth
        )
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("NOTCH HUD"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                NotchHUDSettingsPreview(
                    snapshot: previewSnapshot,
                    isEnabled: availability.isPreviewActive
                )
            }

            notchHUDToggleRow(
                title: L("Notch Live Activity"),
                isEnabled: true,
                isOn: Binding(
                    get: { store.quotaSettings.notchHUDEnabled },
                    set: { store.setNotchHUDEnabled($0) }
                )
            )

            notchHUDDisplayTargetRow(settings: settings)

            if availability.isHiddenOnNonNotchedMac {
                notchHUDNonNotchedNotice()
            }

            notchHUDToggleRow(
                title: L("Auto-hide when idle"),
                isEnabled: settings.notchHUDEnabled,
                isOn: Binding(
                    get: { store.quotaSettings.notchHUDAutoHideWhenIdle },
                    set: { store.setNotchHUDAutoHideWhenIdle($0) }
                )
            )
        }
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: availability.isHiddenOnNonNotchedMac)
    }

    private func notchHUDDisplayTargetRow(settings: QuotaDisplaySettings) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("Display target"))
                .font(ZType.rowTitle)
                .foregroundStyle(settings.notchHUDEnabled ? .primary : .secondary)
            CapsuleSegmentedPicker(
                options: NotchHUDDisplayTarget.allCases,
                title: { $0.shortTitle },
                selection: Binding(
                    get: { store.quotaSettings.notchHUDDisplayTarget },
                    set: { store.setNotchHUDDisplayTarget($0) }
                ),
                expandEqually: true
            )
            .disabled(!settings.notchHUDEnabled)
            .opacity(settings.notchHUDEnabled ? 1.0 : 0.45)
        }
    }

    private func notchHUDNonNotchedNotice() -> some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(warningColor)
                    .padding(.top, 1)
                Text(L("No physical notch detected. Switch to Primary display to show the virtual HUD."))
                    .font(ZType.micro)
                    .foregroundStyle(warningColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .center, spacing: 6) {
                launchAtLoginActionButton(title: L("Show on primary display")) {
                    performMicroAction {
                        store.setNotchHUDDisplayTarget(.primaryDisplay)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(warningColor.opacity(colorScheme == .dark ? 0.12 : 0.08), in: shape)
        .overlay { shape.strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5) }
    }

    private func notchHUDToggleRow(title: String, isEnabled: Bool, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(ZType.rowTitle)
                .foregroundStyle(isEnabled ? .primary : .secondary)
            Spacer(minLength: 6)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
                .disabled(!isEnabled)
                .opacity(isEnabled ? 1.0 : 0.45)
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func alertsSection(settings: QuotaDisplaySettings) -> some View {
        let alertsControlsActive = settings.alertsEnabled
            || settings.webhookDestinations.contains(where: \.isEnabled)
        return VStack(alignment: .leading, spacing: 7) {
            Text(L("ALERTS"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Desktop notifications"))
                        .font(ZType.rowTitle)
                        .foregroundStyle(.primary)
                    Text(L("macOS banners only. Active webhooks still fire."))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { store.quotaSettings.alertsEnabled },
                    set: { store.setQuotaAlertsEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
            }
            .hoverRowHighlight()
            .accessibilityElement(children: .combine)

            alertsThresholdRow(settings: settings, isActive: alertsControlsActive)
            alertsResetRow(settings: settings, isActive: alertsControlsActive)
            alertsAuthExpiredRow(settings: settings)
            alertsPermissionRow(status: store.notificationAuthStatus)
            if let notice = store.testNotificationNotice {
                CredentialStatusNoticeView(notice: notice)
            }
            QuotaWebhookSettingsSection(settings: settings)
        }
    }

    private func alertsThresholdRow(settings: QuotaDisplaySettings, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Low threshold"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(isActive ? .primary : .secondary)
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    ForEach(QuotaDisplaySettings.thresholdPresets, id: \.self) { percent in
                        let selected = settings.lowThresholdPercent == percent
                        Button {
                            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                                store.setQuotaAlertThreshold(percent)
                            }
                        } label: {
                            Text("\(percent)%")
                                .font((selected ? ZType.microSemibold : ZType.microMedium).monospacedDigit())
                        }
                        .buttonStyle(FilterPillButtonStyle(isSelected: selected))
                    }
                }
                .disabled(!isActive)
                .opacity(isActive ? 1.0 : 0.45)
            }

            Text(L("Triggers when remaining quota drops to or below this level"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func alertsResetRow(settings _: QuotaDisplaySettings, isActive: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Notify on reset"))
                .font(ZType.rowTitle)
                .foregroundStyle(isActive ? .primary : .secondary)
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { store.quotaSettings.notifyOnReset },
                set: { store.setQuotaAlertNotifyOnReset($0) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .disabled(!isActive)
            .opacity(isActive ? 1.0 : 0.45)
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func alertsAuthExpiredRow(settings: QuotaDisplaySettings) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 8) {
                Text(L("Notify on expired credentials"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(settings.alertsEnabled ? .primary : .secondary)
                Spacer(minLength: 6)
                Toggle("", isOn: Binding(
                    get: { store.quotaSettings.notifyOnAuthExpired },
                    set: { store.setQuotaAlertNotifyOnAuthExpired($0) }
                ))
                .labelsHidden()
                .toggleStyle(ZSwitchStyle())
                .fixedSize()
                .disabled(!settings.alertsEnabled)
                .opacity(settings.alertsEnabled ? 1.0 : 0.45)
            }

            Text(L("Alert once via macOS notification and webhooks when a login expires"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .hoverRowHighlight()
        .accessibilityElement(children: .combine)
    }

    private func alertsPermissionRow(status: QuotaNotificationAuthStatus) -> some View {
        HStack(alignment: .center, spacing: 6) {
            alertPermissionLabel(status: status)
            Spacer(minLength: 6)
            if status == .denied {
                Button {
                    store.openNotificationSettings()
                } label: {
                    Text(L("Open System Settings"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(
                    HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10)
                )
            } else {
                Button {
                    store.sendTestQuotaNotification()
                } label: {
                    Text(L("Send test"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(
                    HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10)
                )
                .disabled(status == .unavailable)
                .opacity(status == .unavailable ? 0.45 : 1.0)
            }
        }
        .padding(.top, 1)
    }

    private func alertPermissionLabel(status: QuotaNotificationAuthStatus) -> some View {
        let iconName: String
        let iconColor: Color
        let message: String

        switch status {
        case .authorized:
            iconName = "checkmark.circle.fill"
            iconColor = ZColor.positive(for: colorScheme)
            message = L("Notifications allowed")
        case .denied:
            iconName = "exclamationmark.triangle.fill"
            iconColor = ZColor.warning(for: colorScheme)
            message = L("Notifications blocked")
        case .notDetermined:
            iconName = "bell"
            iconColor = .secondary
            message = L("Permission requested on enable")
        case .unavailable:
            iconName = "bell.slash"
            iconColor = .secondary
            message = L("Notifications require app bundle")
        }

        return HStack(alignment: .center, spacing: 4) {
            Image(systemName: iconName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(iconColor)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(status == .denied ? ZColor.warning(for: colorScheme) : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private enum EffectiveLegendState: Equatable {
        case uniform(StatusBarProviderStyle)
        case mixed
    }

    private func providersAndKeysSection() -> some View {
        ProvidersAndKeysSectionView(zAiKeyInputBinding: apiKeyInput)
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
        if let uniform = mode.uniformStyle {
            let legend = uniform.legend(orientation: orientation)
            guard mode.items.count > 1 else { return legend }
            let names = mode.items.map(\.quota.provider).joined(separator: " → ")
            let orderLabel = prefersChinese ? "从左到右：\(names)" : "Left to right: \(names)"
            return "\(legend)\n\(orderLabel)"
        }
        let labeledNames = mode.items.map { item in
            let styleName = item.style.shortTitle
            return prefersChinese ? "\(item.quota.provider)（\(styleName)）" : "\(item.quota.provider) (\(styleName))"
        }.joined(separator: " → ")
        let orderLine = prefersChinese ? "从左到右：\(labeledNames)" : "Left to right: \(labeledNames)"

        var groups: [(style: StatusBarProviderStyle, providers: [String])] = []
        for item in mode.items {
            if let idx = groups.firstIndex(where: { $0.style == item.style }) {
                groups[idx].providers.append(item.quota.provider)
            } else {
                groups.append((style: item.style, providers: [item.quota.provider]))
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

        return HStack(alignment: .center, spacing: 7) {
            menuBarRowSelectionButton(
                item: item,
                subtitle: subtitle,
                rowA11y: rowA11y,
                cannotDeselect: cannotDeselect,
                atCapacity: atCapacity
            )
            menuBarRowTrailingControls(
                item: item,
                settings: settings,
                selectedIndex: selectedIndex,
                selectedCount: selectedCount,
                atCapacity: atCapacity
            )
        }
        .hoverRowHighlight()
        .contextMenu {
            hideProviderContextMenuItem(key: item.key)
        }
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
                ProviderStyleMenuButton(
                    providerName: item.displayName,
                    customStyle: settings.customStyle(forProvider: item.key),
                    defaultStyle: settings.defaultProviderStyle
                ) { chosen in
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        store.setStatusBarProviderStyle(chosen, forProvider: item.key)
                    }
                }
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
            performMicroAction {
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
        HStack(spacing: 2) {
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
                    .foregroundStyle(index == 0 ? Color.secondary.opacity(0.3) : Color.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.04)
            )
            .disabled(index == 0)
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
                    .foregroundStyle(index == selectedCount - 1 ? Color.secondary.opacity(0.3) : Color.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.04)
            )
            .disabled(index == selectedCount - 1)
            .accessibleIconButton(Self.reorderActionLabel(providerName: item.displayName, direction: .moveDown))
        }
    }

    private func topBarSection(
        enabledSupplementary: [ProviderQuota],
        availableSupplementary: [ProviderQuota],
        hasMenuBarQuotas: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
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
        Button {
            performMicroAction {
                showAvailableTopBarProviders.toggle()
            }
        } label: {
            HStack(alignment: .center, spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showAvailableTopBarProviders ? 90 : 0))
                Text(L("POPOVER HEADER"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                topBarCountBadge(badgeTitle)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverRowHighlight()

        if showAvailableTopBarProviders {
            VStack(spacing: 4) {
                ForEach(availableSupplementary) { quota in
                    todayCardRow(quota: quota, isOptedIn: false)
                }
            }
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
        HStack(alignment: .center, spacing: 6) {
            Text(L("POPOVER HEADER"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if !availableSupplementary.isEmpty {
                topBarToggleMoreButton(title: showAvailableTopBarProviders ? L("Collapse") : summaryTitle)
            } else {
                topBarCountBadge(summaryTitle)
            }
        }
        .frame(height: 18)

        VStack(spacing: 4) {
            ForEach(enabledSupplementary) { quota in
                todayCardRow(quota: quota, isOptedIn: true)
            }
        }

        if showAvailableTopBarProviders, !availableSupplementary.isEmpty {
            CardHairline()
            VStack(spacing: 4) {
                ForEach(availableSupplementary) { quota in
                    todayCardRow(quota: quota, isOptedIn: false)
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
            performMicroAction {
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
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                Button {
                    performMicroAction {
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
            .hoverRowHighlight()

            if showHiddenProviders {
                VStack(spacing: 3) {
                    ForEach(items) { item in
                        hiddenProviderRow(item: item, detectedByKey: detectedByKey)
                    }
                }
            }
        }
    }

    private func restoreAllHiddenProvidersButton(
        items: [HiddenProviderItem],
        detectedByKey: [String: ProviderQuota]
    ) -> some View {
        Button {
            performMicroAction {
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
                performMicroAction {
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
            shownStatusBarKeys: Set(store.statusBarQuotas.map(\.canonicalKey))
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
            performMicroAction {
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
            performMicroAction {
                store.hideQuotaProvider(key)
            }
        } label: {
            Label(L("Stop tracking and hide"), systemImage: "eye.slash")
        }
    }

    private func todayCardRow(
        quota: ProviderQuota,
        isOptedIn: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(quota.provider)
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(Self.metricsSummary(for: quota, orientation: store.quotaSettings.quotaOrientation))
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(Color.secondary.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            hideProviderButton(key: quota.canonicalKey, displayName: quota.provider)
            Toggle(quota.provider, isOn: Binding(
                get: { isOptedIn },
                set: { _ in store.toggleTodayCardProvider(quota.canonicalKey) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .accessibilityLabel(quota.provider)
        }
        .hoverRowHighlight()
        .contextMenu {
            hideProviderContextMenuItem(key: quota.canonicalKey)
        }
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
        quota.metrics.prefix(3).compactMap { metric in
            if let labeled = QuotaOrientationFormatter.labeledPercent(
                fromRemaining: metric.remainingPercent,
                orientation: orientation,
                chinese: chinese
            ) {
                return "\(metric.label) \(labeled)"
            }
            if let label = metric.remainingLabel, !label.isEmpty {
                return "\(metric.label) \(label)"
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
    let shownStatusBar: [ProviderQuota]
    let hasAnyDetectedWindowQuota: Bool
    let hasVisibleWindowQuota: Bool
    let settings: QuotaDisplaySettings
    let tokens: String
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
        let useLiveMode = settings.statusBarSourceMode == .autoLimiting && !statusBarState.content.mode.items.isEmpty
        let mode: StatusBarQuotaMode = useLiveMode ? statusBarState.content.mode : preview.mode
        let isSample = preview.isSample
        let readout = StatusBarView.readoutText(
            mode: mode,
            tokens: tokens,
            readoutMode: settings.readoutMode,
            quotaOrientation: settings.quotaOrientation,
            now: previewNow
        )
        MetricWell(horizontalPadding: 7, verticalPadding: 4, cornerRadius: 6) {
            HStack(alignment: .center, spacing: 4) {
                StatusBarQuotaGauge(
                    mode: mode,
                    quotaOrientation: settings.quotaOrientation,
                    now: previewNow
                )
                if let readout {
                    Text(readout)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .frame(minWidth: 56, minHeight: 18, maxHeight: 18, alignment: .center)
            .opacity(isSample ? 0.5 : 1.0)
            .animation(ZMotion.micro(reduceMotion: reduceMotion), value: mode)
            .animation(ZMotion.micro(reduceMotion: reduceMotion), value: settings.readoutMode)
            .animation(ZMotion.micro(reduceMotion: reduceMotion), value: settings.quotaOrientation)
        }
        .fixedSize()
        .help(tooltip)
    }
}

@MainActor
private func renderStyleGlyphImage(for style: StatusBarProviderStyle, colorScheme: ColorScheme) -> NSImage? {
    let renderer = ImageRenderer(
        content: StatusBarStyleGlyph(style: style)
            .foregroundStyle(.primary)
            .environment(\.colorScheme, colorScheme)
    )
    renderer.scale = 2
    guard let image = renderer.nsImage else { return nil }
    image.size = NSSize(width: 12, height: 12)
    return image
}

private struct DefaultStyleMenuButton: View {
    let selectedStyle: StatusBarProviderStyle
    let onSelect: (StatusBarProviderStyle) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tooltipText = "\(L("Default style")): \(selectedStyle.menuTitle)"

        NativeMenuPill(
            items: {
                menuItems()
            },
            yOffset: 4,
            animateHover: true,
            capsuleHitShape: true,
            accessibilityLabel: tooltipText,
            label: { hovering in
                HStack(alignment: .center, spacing: 5) {
                    StatusBarStyleGlyph(style: selectedStyle)
                        .foregroundStyle(.primary)
                    Text(selectedStyle.menuTitle)
                        .font(ZType.microMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 6.5, weight: .semibold))
                        .foregroundStyle(Color.secondary.opacity(0.8))
                }
                .padding(.horizontal, 8)
                .frame(height: 22, alignment: .center)
                .background(pillFillColor(hovering: hovering), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(pillBorderColor(hovering: hovering), lineWidth: 0.5)
                }
            }
        )
        .fixedSize()
        .help(tooltipText)
    }

    private func pillFillColor(hovering: Bool) -> Color {
        Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.14 : 0.09)
                : (hovering ? 0.09 : 0.055)
        )
    }

    private func pillBorderColor(hovering: Bool) -> Color {
        Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.18 : 0.11)
                : (hovering ? 0.13 : 0.08)
        )
    }

    @MainActor
    private func menuItems() -> [NativeMenuItem] {
        StatusBarProviderStyle.allCases.map { option in
            NativeMenuItem(
                title: option.menuTitle,
                isSelected: selectedStyle == option,
                image: renderStyleGlyphImage(for: option, colorScheme: colorScheme)
            ) {
                onSelect(option)
            }
        }
    }
}

private struct ProviderStyleMenuButton: View {
    let providerName: String
    let customStyle: StatusBarProviderStyle?
    let defaultStyle: StatusBarProviderStyle
    let onSelect: (StatusBarProviderStyle?) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var effectiveStyle: StatusBarProviderStyle {
        customStyle ?? defaultStyle
    }

    private var pillLabel: String {
        if let customStyle {
            return customStyle.shortTitle
        }
        return String(format: L("Default · %@"), defaultStyle.shortTitle)
    }

    var body: some View {
        let tooltipText = prefersChinese
            ? "\(providerName)：\(effectiveStyle.menuTitle)"
            : "\(providerName): \(effectiveStyle.menuTitle)"

        NativeMenuPill(
            items: {
                menuItems()
            },
            yOffset: 4,
            animateHover: true,
            capsuleHitShape: true,
            accessibilityLabel: tooltipText,
            label: { hovering in
                HStack(alignment: .center, spacing: 4) {
                    StatusBarStyleGlyph(style: effectiveStyle)
                        .foregroundStyle(.primary)
                    Text(pillLabel)
                        .font(ZType.microMedium)
                        .foregroundStyle(hovering ? Color.primary : Color.secondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 6.5, weight: .semibold))
                        .foregroundStyle(Color.secondary.opacity(0.75))
                }
                .padding(.horizontal, 7)
                .frame(height: 20, alignment: .center)
                .background(pillFillColor(hovering: hovering), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(pillBorderColor(hovering: hovering), lineWidth: 0.5)
                }
            }
        )
        .fixedSize()
        .help(tooltipText)
    }

    private func pillFillColor(hovering: Bool) -> Color {
        Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.13 : 0.08)
                : (hovering ? 0.09 : 0.055)
        )
    }

    private func pillBorderColor(hovering: Bool) -> Color {
        Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.16 : 0.09)
                : (hovering ? 0.12 : 0.07)
        )
    }

    @MainActor
    private func menuItems() -> [NativeMenuItem] {
        var items: [NativeMenuItem] = [
            NativeMenuItem(
                title: String(format: L("Use Default (%@)"), defaultStyle.shortTitle),
                isSelected: customStyle == nil,
                image: renderStyleGlyphImage(for: defaultStyle, colorScheme: colorScheme)
            ) {
                onSelect(nil)
            },
            .separator
        ]
        items.append(contentsOf: StatusBarProviderStyle.allCases.map { option in
            NativeMenuItem(
                title: option.menuTitle,
                isSelected: customStyle == option,
                image: renderStyleGlyphImage(for: option, colorScheme: colorScheme)
            ) {
                onSelect(option)
            }
        })
        return items
    }
}
