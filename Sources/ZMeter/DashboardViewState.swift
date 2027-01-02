import Foundation
import SwiftUI
import ZMeterCore

/// Shared observable state for the menu bar popover `DashboardView`.
/// Owned by `AppDelegate` so user selections and cached layout measurements
/// persist when `popoverHosting.rootView` is detached on popover close.
@MainActor
final class DashboardViewState: ObservableObject {
    @Published var selectedPeriod: TimePeriod
    @Published var periodOffset: Int
    @Published var selectedModelAgent: String?
    @Published var sankeyPinnedTarget: SankeyInteractionTarget?
    @Published var sankeyAnchorNode: SankeyInteractionTarget?
    @Published var expandedQuotaProviders: Set<String>
    @Published var expandedQuotaDetailsProviders: Set<String>
    @Published var restingOverrideProviderKeys: Set<String>
    @Published var scrollContentHeight: CGFloat
    @Published var headerHeight: CGFloat
    @Published var footerHeight: CGFloat

    var hasPinnedSankeyFocus: Bool {
        sankeyPinnedTarget != nil || sankeyAnchorNode != nil || selectedModelAgent != nil
    }

    @discardableResult
    func clearSankeyFocus() -> Bool {
        guard hasPinnedSankeyFocus else { return false }
        sankeyPinnedTarget = nil
        sankeyAnchorNode = nil
        selectedModelAgent = nil
        return true
    }

    func isRestingOverridden(for rawKey: String) -> Bool {
        let key = QuotaParser.accountKey(for: rawKey)
        return !key.isEmpty && restingOverrideProviderKeys.contains(key)
    }

    func setRestingOverride(_ overridden: Bool, for rawKey: String) {
        let key = QuotaParser.accountKey(for: rawKey)
        guard !key.isEmpty else { return }
        if overridden {
            restingOverrideProviderKeys.insert(key)
        } else {
            restingOverrideProviderKeys.remove(key)
        }
    }

    /// Automatically clears transient `Show anyway` overrides for any provider that is no longer
    /// in the resting state (e.g. refreshed quota rose above 0%, or Rest-when-empty was disabled).
    func pruneRestingOverrides(quotas: [ProviderQuota], settings: QuotaDisplaySettings) {
        guard !restingOverrideProviderKeys.isEmpty else { return }
        let stillRestingKeys = Set(
            quotas
                .filter { QuotaDisplaySettings.isProviderResting($0, settings: settings) }
                .map(\.accountKey)
        )
        let filtered = restingOverrideProviderKeys.intersection(stillRestingKeys)
        if filtered != restingOverrideProviderKeys {
            restingOverrideProviderKeys = filtered
        }
    }

    nonisolated static func defaultSelectedAgent(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let raw = environment["ZMETER_AGENT"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    init(
        selectedPeriod: TimePeriod = TimePeriod.fromEnv(ProcessInfo.processInfo.environment["ZMETER_PERIOD"]),
        periodOffset: Int = 0,
        selectedModelAgent: String? = DashboardViewState.defaultSelectedAgent(),
        expandedQuotaProviders: Set<String> = [],
        expandedQuotaDetailsProviders: Set<String> = [],
        restingOverrideProviderKeys: Set<String> = [],
        scrollContentHeight: CGFloat = ZMetrics.defaultScrollContentHeight,
        headerHeight: CGFloat = ZMetrics.defaultHeaderHeight,
        footerHeight: CGFloat = ZMetrics.defaultFooterHeight
    ) {
        self.selectedPeriod = selectedPeriod
        self.periodOffset = min(0, periodOffset)
        self.selectedModelAgent = selectedModelAgent
        self.expandedQuotaProviders = expandedQuotaProviders
        self.expandedQuotaDetailsProviders = expandedQuotaDetailsProviders
        self.restingOverrideProviderKeys = restingOverrideProviderKeys
        self.scrollContentHeight = scrollContentHeight
        self.headerHeight = headerHeight
        self.footerHeight = footerHeight
    }
}
