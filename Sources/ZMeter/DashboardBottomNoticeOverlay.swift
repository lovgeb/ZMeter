import SwiftUI
import ZMeterCore

/// Floating bottom overlay in `DashboardView` that stacks export notices and
/// provider-order/mode-switch undo banners without overlapping or shifting scroll content.
struct DashboardBottomNoticeOverlay: View {
    let isShowingSettings: Bool

    @EnvironmentObject private var store: Store
    @EnvironmentObject private var usageStore: UsageStore
    @EnvironmentObject private var quotaStore: QuotaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var bannerTransition: AnyTransition {
        ZMotion.shouldReduce(reduceMotion)
            ? .identity
            : .move(edge: .bottom).combined(with: .opacity)
    }

    var body: some View {
        let exportNotice = isShowingSettings ? nil : usageStore.exportNotice
        let undoSnapshot = isShowingSettings ? nil : quotaStore.providerOrderUndoSnapshot
        VStack(spacing: 6) {
            if let notice = exportNotice {
                floatingContainer {
                    ExportNoticeBanner(notice: notice) {
                        withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                            store.dismissExportNotice()
                        }
                    }
                }
                .transition(bannerTransition)
            }
            if let snapshot = undoSnapshot {
                floatingContainer {
                    ProviderOrderUndoBanner(
                        snapshot: snapshot,
                        onUndo: {
                            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                                store.undoLastProviderReorder()
                            }
                        },
                        onDismiss: {
                            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                                store.dismissProviderOrderUndoBanner()
                            }
                        },
                        onTimeout: { id in
                            withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                                store.dismissProviderOrderUndoBanner(matchingID: id)
                            }
                        }
                    )
                }
                .transition(bannerTransition)
            }
        }
        .padding(.horizontal, ZMetrics.contentPadding)
        .padding(.bottom, exportNotice != nil || undoSnapshot != nil ? 8 : 0)
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: exportNotice?.id)
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: undoSnapshot?.id)
    }

    private func floatingContainer(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .background(
                .regularMaterial,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .shadow(
                color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14),
                radius: 8,
                y: 3
            )
    }
}
