import AppKit
import SwiftUI
import ZMeterCore
import ZMeterShared

/// Top-level sections in the embedded popover Settings view.
enum SettingsTab: String, CaseIterable, Identifiable, Equatable, Hashable {
    case general
    case menuBar
    case providers

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .general:
            "gearshape"
        case .menuBar:
            "menubar.rectangle"
        case .providers:
            "key.fill"
        }
    }

    var shortcutDigit: String {
        switch self {
        case .general:
            "1"
        case .menuBar:
            "2"
        case .providers:
            "3"
        }
    }

    var shortcutDisplay: String {
        "⌘\(shortcutDigit)"
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .general:
            "1"
        case .menuBar:
            "2"
        case .providers:
            "3"
        }
    }

    func title(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .general:
            L("General", chinese: chinese)
        case .menuBar:
            L("Menu Bar", chinese: chinese)
        case .providers:
            L("Providers", chinese: chinese)
        }
    }

    func tooltip(chinese: Bool = prefersChinese) -> String {
        ZChromeInteraction.shortcutTooltip(title(chinese: chinese), shortcut: shortcutDisplay)
    }

    init(_ deepLinkTab: WidgetDeepLink.SettingsTab) {
        switch deepLinkTab {
        case .general:
            self = .general
        case .menuBar:
            self = .menuBar
        case .providers:
            self = .providers
        }
    }
}

/// Typed scroll anchors for deep-linking and search navigation to specific cards within embedded Settings tabs.
enum SettingsSectionAnchor: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    // General tab
    case general = "settings-section-general"
    case paceSchedule = "settings-section-pace-schedule"
    case spendBudget = "settings-section-spend-budget"
    case keepAwake = "settings-section-keep-awake"
    case localAPI = "settings-section-local-api"
    case portablePreferences = "settings-section-portable-preferences"

    // Menu Bar tab
    case menuBar = "settings-section-menu-bar"
    case popoverHeader = "settings-section-popover-header"
    case hiddenProviders = "settings-section-hidden-providers"

    // Providers tab
    case keychainAccess = "settings-section-keychain-access"
    case providersAndKeys = "settings-section-providers-and-keys"
    case accountProfiles = "settings-section-account-profiles"
    case localRuntimes = "settings-section-local-runtimes"
    case localExtensions = "settings-section-local-extensions"
    case customPricing = "settings-section-custom-pricing"

    var id: String { rawValue }

    var tab: SettingsTab {
        switch self {
        case .general, .paceSchedule, .spendBudget, .keepAwake, .localAPI, .portablePreferences:
            .general
        case .menuBar, .popoverHeader, .hiddenProviders:
            .menuBar
        case .keychainAccess, .providersAndKeys, .accountProfiles, .localRuntimes, .localExtensions, .customPricing:
            .providers
        }
    }
}

/// Observable state helper for standalone previews/snapshots of Settings tabs.
@MainActor
final class SettingsWindowState: ObservableObject {
    @Published var selectedTab: SettingsTab
    @Published var apiKeyInput: String
    @Published var searchQuery: String

    init(selectedTab: SettingsTab = .general, apiKeyInput: String = "", searchQuery: String = "") {
        self.selectedTab = selectedTab
        self.apiKeyInput = apiKeyInput
        self.searchQuery = searchQuery
    }
}

private struct SettingsTabButtonStyle: ButtonStyle {
    let isFocused: Bool
    let shape: RoundedRectangle
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled && configuration.isPressed ? ZChromeInteraction.pressedOpacity : 1.0)
            .chromeFocusBorder(in: shape, isFocused: isFocused)
            .contentShape(shape)
    }
}

/// Shared navigation header + segmented tab bar + search bar for embedded Settings inside the popover.
struct SettingsNavigationHeader: View {
    @Binding var selectedTab: SettingsTab
    @Binding var searchQuery: String
    var searchFocusRequestID: Int = 0
    var isRecordingShortcut: Bool = false
    var hasUnsavedProviderDrafts: Bool = false
    var onBack: (() -> Void)?
    var onSubmitSearch: (() -> Void)?
    @State private var hoveredTab: SettingsTab?
    @FocusState private var focusedTab: SettingsTab?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        selectedTab: Binding<SettingsTab>,
        searchQuery: Binding<String> = .constant(""),
        searchFocusRequestID: Int = 0,
        isRecordingShortcut: Bool = false,
        hasUnsavedProviderDrafts: Bool = false,
        onBack: (() -> Void)? = nil,
        onSubmitSearch: (() -> Void)? = nil
    ) {
        _selectedTab = selectedTab
        _searchQuery = searchQuery
        self.searchFocusRequestID = searchFocusRequestID
        self.isRecordingShortcut = isRecordingShortcut
        self.hasUnsavedProviderDrafts = hasUnsavedProviderDrafts
        self.onBack = onBack
        self.onSubmitSearch = onSubmitSearch
    }

    nonisolated static func backTooltip(chinese: Bool = prefersChinese) -> String {
        ZChromeInteraction.shortcutTooltip(L("Back", chinese: chinese), shortcut: "Esc")
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Text(L("Settings"))
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let onBack {
                    HStack {
                        Button(action: onBack) {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(L("Back"))
                                    .font(ZType.captionMedium)
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(
                            HoverPillButtonStyle(
                                horizontalPadding: 6,
                                verticalPadding: 3,
                                cornerRadius: 6,
                                baseOpacity: 0.08
                            )
                        )
                        .help(Self.backTooltip())
                        .accessibilityLabel(L("Back"))
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(minHeight: 22)

            tabBar

            SettingsSearchField(
                query: $searchQuery,
                focusRequestID: searchFocusRequestID,
                isDisabled: isRecordingShortcut,
                onSubmit: onSubmitSearch
            )
        }
        .padding(.horizontal, ZMetrics.contentPadding)
        .padding(.top, 9)
        .padding(.bottom, 8)
    }

    private var tabBar: some View {
        HStack(spacing: 5) {
            ForEach(SettingsTab.allCases) { tab in
                tabButton(for: tab)
            }
        }
        .padding(3.5)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07),
                    lineWidth: 0.5
                )
        }
    }

    private func tabButton(for tab: SettingsTab) -> some View {
        let isSelected = selectedTab == tab
        let isHovered = ZChromeInteraction.effectiveHovering(
            hoveredTab == tab,
            isEnabled: !isRecordingShortcut,
            isSelected: isSelected
        )
        let isFocused = focusedTab == tab
        let title = tab.title()
        let showsUnsavedDot = tab == .providers && hasUnsavedProviderDrafts
        let accessibilityTitle = showsUnsavedDot ? String(format: L("%@, unsaved draft"), title) : title
        let shape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)
        return Button {
            let select = { selectedTab = tab }
            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                withAnimation(anim, select)
            } else {
                select()
            }
        } label: {
            tabLabel(for: tab, title: title, isSelected: isSelected, showsUnsavedDot: showsUnsavedDot)
                .foregroundStyle(tabForeground(isSelected: isSelected, isHovered: isHovered))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(tabFill(isSelected: isSelected, isHovered: isHovered), in: shape)
                .overlay {
                    if isSelected {
                        shape.strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                            lineWidth: 0.5
                        )
                    }
                }
        }
        .buttonStyle(SettingsTabButtonStyle(isFocused: isFocused, shape: shape))
        .focused($focusedTab, equals: tab)
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hoveredTab = inside ? tab : (hoveredTab == tab ? nil : hoveredTab)
            }
        }
        .keyboardShortcut(tab.shortcutKey, modifiers: .command)
        .disabled(isRecordingShortcut)
        .help(tab.tooltip())
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private func tabForeground(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return Color.primary
        }
        if isHovered {
            return Color.primary.opacity(ZChromeInteraction.unselectedTabHoverLabelOpacity)
        }
        return Color.secondary
    }

    private func tabLabel(for tab: SettingsTab, title: String, isSelected: Bool, showsUnsavedDot: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: tab.symbolName)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
            Text(title)
                .font(isSelected ? ZType.captionSemibold : ZType.captionMedium)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            if showsUnsavedDot {
                Circle()
                    .fill(ZColor.warning(for: colorScheme))
                    .frame(width: 5.5, height: 5.5)
                    .help(L("Unsaved draft"))
                    .accessibilityHidden(true)
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
        }
        .animation(ZMotion.micro(reduceMotion: reduceMotion), value: showsUnsavedDot)
    }

    private func tabFill(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return colorScheme == .dark
                ? Color.white.opacity(0.14)
                : Color.white.opacity(0.92)
        }
        if isHovered {
            return Color.primary.opacity(ZChromeInteraction.unselectedTabHoverFillOpacity)
        }
        return .clear
    }
}

/// Embedded tabbed Settings view matching the unified 420pt popover width.
/// Also used directly by snapshots and layout unit tests.
struct SettingsWindowView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @ObservedObject var state: SettingsWindowState
    var showsTabBar: Bool = true
    var onBack: (() -> Void)?
    var onRender: (() -> Void)?

    var body: some View {
        onRender?()
        return VStack(spacing: 0) {
            if showsTabBar {
                SettingsNavigationHeader(
                    selectedTab: $state.selectedTab,
                    searchQuery: $state.searchQuery,
                    isRecordingShortcut: settingsStore.isRecordingGlobalHotkey,
                    hasUnsavedProviderDrafts: store.hasUnsavedProviderOrExtensionDrafts,
                    onBack: onBack
                )
                CardHairline()
            }

            ScrollView {
                QuotaSettingsView(
                    selectedTab: state.selectedTab,
                    searchQuery: state.searchQuery,
                    onSelectSearchResult: { result in
                        state.selectedTab = result.tab
                        state.searchQuery = ""
                        if let providerKey = result.providerKey {
                            store.settingsExpandedProviderKey = providerKey
                        }
                    }
                )
                .padding(.horizontal, ZMetrics.contentPadding)
                .padding(.top, 10)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .frame(width: ZMetrics.popoverWidth)
        .onAppear {
            store.refreshLaunchAtLoginStatus()
        }
    }
}
