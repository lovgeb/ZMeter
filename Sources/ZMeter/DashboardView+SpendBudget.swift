import SwiftUI
import ZMeterCore

extension DashboardView {
    @ViewBuilder
    func spendBudgetBanner() -> some View {
        if let breach = store.topVisibleSpendBudgetBreach {
            let accentColor = breach.severity == .overage
                ? ZColor.critical(for: colorScheme)
                : ZColor.warning(for: colorScheme)
            let iconName = breach.severity == .overage
                ? "exclamationmark.triangle.fill"
                : "exclamationmark.triangle"
            let title = SpendBudgetFormatter.breachTitle(
                for: breach,
                agentDisplayName: { AgentStyle.displayName(for: $0) }
            )
            let detail = SpendBudgetFormatter.breachDetail(
                for: breach,
                currencyContext: store.currencyDisplayContext
            )
            PopoverAlertBannerCard(
                iconName: iconName,
                title: title,
                detail: detail,
                accentColor: accentColor,
                onDismiss: {
                    if let animation = ZMotion.state(reduceMotion: reduceMotion) {
                        withAnimation(animation) {
                            store.dismissSpendBudgetBreach(breach)
                        }
                    } else {
                        store.dismissSpendBudgetBreach(breach)
                    }
                },
                content: {
                    HStack(spacing: 6) {
                        BannerSecondaryPillButton(title: L("Review caps")) {
                            store.openSettings(tab: .general, section: .spendBudget)
                        }
                        Spacer(minLength: 0)
                    }
                }
            )
            .transition(
                ZMotion.shouldReduce(reduceMotion)
                    ? .identity
                    : .opacity.combined(with: .move(edge: .top))
            )
        }
    }
}
