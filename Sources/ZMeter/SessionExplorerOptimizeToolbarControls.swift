import SwiftUI
import ZMeterCore

/// Optimize-mode toolbar controls: time range menu, category filter pills,
/// read-only scan caption, and manual Rescan trigger.
struct SessionExplorerOptimizeToolbarControls: View {
    @ObservedObject var state: SessionExplorerWindowState
    let isScanning: Bool
    let paneBorder: Color
    let onRescan: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            timeWindowMenu
            categoryFilterPills
            Spacer(minLength: 4)
            trailingRescanControls
        }
    }

    private var timeWindowMenu: some View {
        SessionExplorerToolbarMenu(
            title: state.optimizeTimeWindow.label,
            leadingSystemImage: "clock",
            paneBorder: paneBorder
        ) {
            ForEach(TokenWasteTimeWindow.allCases) { window in
                Button {
                    state.optimizeTimeWindow = window
                } label: {
                    if state.optimizeTimeWindow == window {
                        Label(window.label, systemImage: "checkmark")
                    } else {
                        Text(window.label)
                    }
                }
            }
        }
    }

    private var categoryFilterPills: some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            ForEach(TokenWasteCategoryFilter.allCases) { filter in
                categoryPill(for: filter)
            }
        }
    }

    private func categoryPill(for filter: TokenWasteCategoryFilter) -> some View {
        let isSelected = state.optimizeCategoryFilter == filter
        let accent = ZColor.positive(for: colorScheme)
        let shape = RoundedRectangle(
            cornerRadius: SessionExplorerToolbarMetrics.cornerRadius,
            style: .continuous
        )
        return Button {
            state.optimizeCategoryFilter = filter
        } label: {
            Text(filter.label)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? accent : .secondary)
                .lineLimit(1)
                .padding(.horizontal, SessionExplorerToolbarMetrics.pillHorizontalPadding)
                .padding(.vertical, SessionExplorerToolbarMetrics.pillVerticalPadding)
                .background(
                    isSelected
                        ? accent.opacity(colorScheme == .dark ? 0.16 : 0.12)
                        : SessionExplorerToolbarMetrics.pillBackground(for: colorScheme),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(
                        isSelected ? accent.opacity(0.35) : paneBorder,
                        lineWidth: SessionExplorerToolbarMetrics.borderWidth
                    )
                }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var trailingRescanControls: some View {
        let accent = ZColor.positive(for: colorScheme)
        let shape = RoundedRectangle(
            cornerRadius: SessionExplorerToolbarMetrics.cornerRadius,
            style: .continuous
        )
        return HStack(spacing: 8) {
            Text(L("Read-only local scan"))
                .font(ZType.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Button(action: onRescan) {
                HStack(spacing: 5) {
                    if isScanning {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(isScanning ? L("Scanning…") : L("Rescan"))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 10)
                .padding(.vertical, SessionExplorerToolbarMetrics.pillVerticalPadding)
                .background(
                    accent.opacity(colorScheme == .dark ? 0.16 : 0.12),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(
                        accent.opacity(0.35),
                        lineWidth: SessionExplorerToolbarMetrics.borderWidth
                    )
                }
            }
            .buttonStyle(.plain)
            .disabled(isScanning)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}
