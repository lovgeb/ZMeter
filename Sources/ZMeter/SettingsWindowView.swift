import SwiftUI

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
                    hasUnsavedGeneralDrafts: store.hasUnsavedGeneralDrafts,
                    hasUnsavedProviderDrafts: store.hasUnsavedProviderKeyDrafts,
                    hasUnsavedAdvancedDrafts: store.hasUnsavedExtensionSecretDrafts,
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
