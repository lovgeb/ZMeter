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
        scrollContentHeight: CGFloat = ZMetrics.defaultScrollContentHeight,
        headerHeight: CGFloat = ZMetrics.defaultHeaderHeight,
        footerHeight: CGFloat = ZMetrics.defaultFooterHeight
    ) {
        self.selectedPeriod = selectedPeriod
        self.periodOffset = min(0, periodOffset)
        self.selectedModelAgent = selectedModelAgent
        self.expandedQuotaProviders = expandedQuotaProviders
        self.expandedQuotaDetailsProviders = expandedQuotaDetailsProviders
        self.scrollContentHeight = scrollContentHeight
        self.headerHeight = headerHeight
        self.footerHeight = footerHeight
    }
}
