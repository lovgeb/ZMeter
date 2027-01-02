import SwiftUI
import ZMeterCore

extension DashboardView {
    @ViewBuilder
    func autoRefreshConstraintBanner() -> some View {
        if let reason = store.autoRefreshConstraintReason, !store.isAutoRefreshConstraintBannerDismissed {
            let accentColor = ZColor.warning(for: colorScheme)
            PopoverAlertBannerCard(
                iconName: reason.bannerSymbolName,
                title: reason.dashboardBannerTitle(),
                detail: reason.dashboardBannerDetail(),
                accentColor: accentColor,
                onDismiss: {
                    if let animation = ZMotion.state(reduceMotion: reduceMotion) {
                        withAnimation(animation) {
                            store.dismissAutoRefreshConstraintBanner()
                        }
                    } else {
                        store.dismissAutoRefreshConstraintBanner()
                    }
                },
                content: {
                    HStack(spacing: 6) {
                        BannerSecondaryPillButton(title: L("Refresh now")) {
                            store.refresh(force: true)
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
